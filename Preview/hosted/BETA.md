# Operate the self-service private beta

**Current path** · [Prepare the integration with the existing test Hub](INTEGRATION.md).
Use the single beta at `hub.test.b4.run`. Its preparation is read-only and
the templates default to disabled. The launchers refuse to create a separate
environment while the beta exists. Get owner approval before adding paid
resources or storing credentials.

## Historical isolated rehearsal

Use this runbook for one attended, disposable `self-service-v1` stack in the
Ohio test account. Invited clients use HTTPS without an AWS account or SSH
tunnel. The operator owns enrollment, deployment approval, recovery and teardown.
Use a fresh Mac profile, a synthetic account and only the reviewed Release Team
sample. Keep production, shared Hub infrastructure and real conversations out
of this trial.

## Estimate and schedule before provisioning

Plan for **$0.11–$0.13 per hour** of AWS infrastructure in `us-east-2`, about
$0.44–$0.52 over four hours. **Allow under $2 for one four-hour rehearsal**
with modest traffic, a small backup and one short private deployment. These
are planning estimates. Check current prices, account terms and teardown
authority before `up`. Set independent billing alerts.

| Cost | Assumption to check |
| --- | --- |
| [EC2](https://aws.amazon.com/ec2/pricing/on-demand/), [IPv4](https://aws.amazon.com/vpc/pricing/) and [EBS](https://aws.amazon.com/ebs/pricing/) | Linux arm64 t4g.small web host and t4g.medium worker, each with one public IPv4 address and 20 GiB encrypted gp3 |
| [RDS for PostgreSQL](https://aws.amazon.com/rds/postgresql/pricing/) | Single-AZ db.t4g.micro, 20 GiB gp3, seven-day automated backup retention while the stack exists |
| [Application Load Balancer](https://aws.amazon.com/elasticloadbalancing/pricing/), [API Gateway](https://aws.amazon.com/api-gateway/pricing/) and [S3](https://aws.amazon.com/s3/pricing/) | One internal load balancer and HTTPS API, low request volume and three private versioned buckets. Include transfer, alarms, secret storage and taxes where applicable. |
| [LangSmith billing](https://docs.langchain.com/langsmith/billing) and [unit prices](https://www.langchain.com/pricing) | One private Serverless Small submission. The admission ledger reserves 15 cents, including 5 cents for submission and 10 cents for the first started hour. No model calls. |

Start the clock at `up`. Finish setup, enrollment, approval and backup **within
120 minutes**. After that, only stack status, worker inspection, pause, receipts,
drain and destruction remain available through `beta.py`. Each host schedules
termination 210 minutes after boot. Finish provider cleanup well before then.
Host shutdown leaves other resources billable. A reservation limits submissions
and cannot cap the invoice.

## Prepare a private run directory

Work from the b4app repository root on a trusted Apple silicon Mac. Use
Python 3.11+ with boto3, AWS CLI v2, the Session Manager plugin, OpenSSH, jq,
Node 24, Docker for arm64 Linux, Xcode 26.6, XcodeGen and the pinned Swift
dependencies. Supply PostgreSQL 17 client tools separately. The app's bundled
PostgreSQL server supports the local restore drill.

Authenticate the named AWS profile `b4hub-test` in account `355069727528`.
Clear all `AWS_*` environment overrides. Use an absolute physical directory
outside the checkout and watched folders. Keep it on private local storage
through the final audit. Disable shell tracing.

```bash
umask 077
base=$(mktemp -d /private/tmp/b4beta.XXXXXXXX)
run="$base/run"
mkdir -m 700 "$base/images" "$run"
export B4_BETA_PG_BIN="$(brew --prefix libpq@17)/bin"
"$B4_BETA_PG_BIN/pg_dump" --version
install -m 600 "${trusted_rds_ca:?Set the verified RDS CA bundle path}" "$base/ca.pem"
```

Use the [RDS trust store](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/UsingWithRDS.SSL.html)
for Ohio. Verify the bundle before staging. Keep the LangSmith control key in a
separate owner-only dotenv file containing `LANGSMITH_API_KEY`. Set
`control_file` to its absolute path. Never place its contents in arguments,
build inputs, logs or the run directory.

```text
<base>/                         0700
  ca.pem                        trusted RDS CA bundle
  workspace                     independently approved US workspace UUID
  images/                       0700
    images                      runtime and builder image IDs, in that order
    runtime.tgz                 both reviewed images
  run/                          0700, empty before up
    intent, state               random stack name, stack identity, project and start time
    id, id.pub, hosts           per-run SSH key pair and pinned host keys
    origin, builder, identity   HTTPS origin, builder ID and synthetic organization/user IDs
    credentials                 generated service secrets and worker seed
    invitation, binding         manual invite and verified Mac project UUID
    writer, reader              acceptance invites for two registrations
    clients.json                temporary session tokens for acceptance recovery
    grant.json                  original paused approval
    provider-pending            deployment cleanup fence
    ready-2, pause-2            acceptance checkpoints
    receipts.json, drained      scoped provider evidence and cleanup confirmation
    backup.json                 exact vault version, size and digest
```

Let the tools create the records under `run/`. Keep generated private files at
0600. Save the absolute `run` path for a second terminal. Share neither the
directory nor its contents with clients.

## Build and check locally

Review the checkout and changes before packaging. The build takes the Hub,
project schema and example from the current commit and includes working-tree
Preview runtime files. Use the `--beta` package with the HTTPS proxy, phone
routes and supervisor. The separate [SSH pilot](README.md) uses different
images and lifecycle commands.

```bash
./Scripts/fetch-postgres.sh
npm --prefix Preview ci --ignore-scripts --no-audit --no-fund
npm --prefix Preview test
python3 -B -m unittest discover -s Preview/hosted -p 'test_*.py'
swift build --build-tests -j 2
B4_PREVIEW_DOCKER_SOCKET="$HOME/.docker/run/docker.sock" \
  bash Preview/hosted/package.sh "$base/images" --beta
```

For a live preview, independently confirm authorization for the exact UUID of
the dedicated US workspace named `b4run`. The following read-only check requires
one matching active workspace and empty deployment and tracing inventories.
Stop on any mismatch. The `pipe` mode is reserved for the operator tool.

```bash
node Preview/hosted/beta-inventory.mjs < "${control_file:?Set the private dotenv path}" > "$base/workspace"
test "$(cat "$base/workspace")" = "${approved_workspace:?Set the reviewed workspace UUID}"
```

## Provision the isolated service

Run one command at a time. Stop on failure and keep the original directory.
Use `status` to check elapsed time and stack state. The CloudFormation stack
creates its own network, public API Gateway endpoint, private load balancer,
two separate host roles, encrypted private PostgreSQL database and stage,
source and vault buckets. Only the operator accesses the vault.

```bash
python3 -B Preview/hosted/beta.py "$run" up
python3 -B Preview/hosted/beta.py "$run" status
python3 -B Preview/hosted/beta.py "$run" connect
python3 -B Preview/hosted/beta.py "$run" stage
python3 -B Preview/hosted/beta.py "$run" setup
origin=$(cat "$run/origin")
project=$(jq -er .project "$run/state")
```

Require `CREATE_COMPLETE`. `connect` pins both SSH host keys through Session
Manager. `stage` verifies the image archive on each host. `setup` uses a temporary
database tunnel with full TLS verification, creates restricted logins, migrates
the Hub and project schema, raises the protocol floor to 2, seeds one synthetic
account and starts the web service. Allow the private listener to become healthy.
Check the HTTPS origin against the stack output before sending any credentials.

```bash
curl --disable --fail --silent --show-error --max-time 10 "$origin/hosted-beta"
curl --disable --fail --silent --show-error --max-time 10 "$origin/readyz" |
  jq -e '.ok and .migrations == "current" and .relay == "ok" and .instances == "ok"
    and .minClientProtocol == 2 and .supportedClientProtocol >= 2 and .maintenance == null'
```

Require `b4-isolated-preview-v1` and a true readiness result. Use the small sample
for transfers. The HTTPS gateway limits a request to 10 MiB including JSON and
base64 overhead, and the integration times out after 29 seconds.

## Choose one client exercise

Use a fresh stack for each exercise. Invited Macs generate a project UUID.
The [automated test](#automated-acceptance) uses the UUID assigned at `up`.

### Invited Macs and phone

Build the hosted Mac app for this exact `origin` using [MAC.md](MAC.md).
Distribution requires the separately authorized Developer ID and Apple
notarization step. Follow [PHONE.md](PHONE.md) to build B4 Status for the
same origin. When the first tester is ready, issue one ten-minute code.

```bash
python3 -B Preview/hosted/beta.py "$run" invite
```

Transfer the contents of `$run/invitation` privately to that Mac's tester.
Keep the code out of logs, arguments and terminal output. Issue the next
invite only after the first is used or expired. Each call replaces the
local file. Both Macs join the same synthetic account.

On the writer Mac, start sync on a clean copy of `Preview/example/project`
with previews off. Check the saved project UUID and tree digest in History.
Restore the exact files on the second Mac into a separate folder and try
the 15-minute phone code. For a backup-only trial, pause sync, confirm the
pause and continue to [recovery](#verify-recovery-and-pause), skipping all
worker and automated test steps.

For a private deployment, **leave the original writer connected and syncing
at generation 1**. Before any pause, edit or preview approval, bind that
reviewed project. Set `mac_project` to its UUID from History.

```bash
printf '%s\n' "${mac_project:?Set the Mac project UUID}" | python3 -B Preview/hosted/beta.py "$run" bind
project=$(cat "$run/binding")
python3 -B Preview/hosted/beta.py "$run" worker < "$control_file"
python3 -B Preview/hosted/beta.py "$run" inspect
```

Binding checks the synthetic organization and owner, active Mac writer and
session, first backup, disabled preview and exact sample digest in the
database. It works once, before the worker grant. `binding` supplies the
worker project for all subsequent commands. Leave `state` intact. Confirm
the paused grant and budget [as below](#start-paused-and-enroll).

On the writer, stop sync and wait for the Hub to confirm. While stopped,
change only `from the changes.` to `as a bullet list.` in
`src/app/release-notes/index.ts`. Use **Set up again…** on that folder,
enable automatic previews and approve backup and deployment. Starting
queues the current files. Verify the saved project, generation and digest
with the tester before activating the worker. Activation can spend the
single submission immediately.

```bash
python3 -B Preview/hosted/beta.py "$run" activate
python3 -B Preview/hosted/beta.py "$run" inspect
python3 -B Preview/hosted/beta.py "$run" receipts
```

Repeat inspection and receipt export until ready or a failure needs
investigation. Match the project in `binding`, the actual saved generation
and tree digest in History, three assistants and 15 reserved cents. A pause
advances the head, so use the observed generation. Check the phone status.
Perform the [backup and restore drill](#verify-recovery-and-pause), then
pause sync and wait for confirmation. Check disabled status on the phone
and forget the code. Proceed to [drain and destroy](#drain-and-destroy).
Coordinate logout after provider cleanup and before deleting the stack.
Skip the automated client test and its marker files for this run.

### Automated acceptance

Reserve both invitations for the automated test. This exercises two Mac
registrations and the phone status client on one Mac. It cannot certify
installation, QR scanning on hardware or physical handoff. The following
steps exercise one billable private preview.

#### Start paused and enroll

In the operator terminal, stage the [supervisor](SUPERVISOR.md) with the
approved key via stdin. Its 45-minute grant starts now. The operator file
records the initial paused grant. `activate` and `pause` change the mounted
copy on the worker.

```bash
python3 -B Preview/hosted/beta.py "$run" worker < "$control_file"
python3 -B Preview/hosted/beta.py "$run" inspect
python3 -B Preview/hosted/beta.py "$run" enroll
```

Confirm a paused state, zero submissions and no outstanding servers. Inspect
the grant privately. Match the owner, project, workspace, pinned image,
baseline and sole editable file `src/app/release-notes/index.ts`. Only one
server is allowed. Its lease ends 30 minutes after reservation or at grant
expiry, whichever comes first.

#### Queue and approve the edit

In a second terminal at the repository root, set `run` to the same absolute
path. Leave CI flags unset. The test stores both session tokens privately
until successful logout.

```bash
umask 077
export B4_PROJECT_TEST_MODE=private-https
export B4_HOSTED_ORIGIN="$(cat "$run/origin")"
export B4_HOSTED_INVITES="$run"
export B4_PROJECT_TEST_ID="$(jq -er .project "$run/state")"
export B4_PROJECT_TEST_SOURCE="$PWD/Preview/example/project"
swift test --skip-build --filter HostedBetaAcceptanceTests/twoMacsAndPhone
```

Wait for the second registration to verify the edited generation 2. Generation
1 is backup-only. The watcher requests a preview for generation 2 and the
client waits up to ten minutes. In the operator terminal, approve the reviewed
grant explicitly. **Activation can submit queued work immediately.**

```bash
python3 -B Preview/hosted/beta.py "$run" activate
python3 -B Preview/hosted/beta.py "$run" inspect
```

Repeat `inspect` after `busy` or while a build is pending. It reads the ledger.
Wait for the client to verify phone status and write `ready-2`. Then collect
the private receipt and check the exact generation and source digest.

```bash
python3 -B Preview/hosted/beta.py "$run" receipts
jq -e --arg project "$project" --arg tree "$(cat "$run/ready-2")" '
  .project == $project and (.receipts | length) == 1 and
  (.receipts[0] | .generation == "2" and .state == "ready" and
    .tree == $tree and .assistants == 3 and .reservedCents == 15)
' "$run/receipts.json"
```

A ready receipt verifies the active private revision, matching owner and peer
assistant discovery and anonymous rejection. It provides no model response.
The phone reads the Hub's recorded state.

## Verify recovery and pause

Both exercises can run an [independent backup and restore](BACKUP.md). The
restore requires the active stack. The automated client waits ten minutes
for permission to pause. If time is short, authorize its pause first and
perform the backup afterward, within the 120-minute operator window.

```bash
python3 -B Preview/hosted/beta.py "$run" backup
python3 -B Preview/hosted/beta_backup.py "$run" restore
```

Keep `backup.json` privately. Require positive table and object counts and
confirmation that local copies were removed. The drill restores a single SQL
snapshot and digest-checked source from the pinned vault version into a
disposable local cluster. It does not switch live traffic.

Invited testers use the Mac controls to pause and finish as described
[above](#invited-macs-and-phone). For **automated acceptance only**, approve
the client pause after reviewing the ready receipt. Keep the worker active
until the test confirms generation 3.

```bash
cp -p "$run/ready-2" "$run/pause-2"
```

Require disabled phone status at generation 3 and both sessions ended.
`clients.json` disappears on success. The Hub pause triggers removal of the
known deployment. The separate operator `pause` command also blocks new work
and starts removal, so issuing it early can interrupt the acceptance test.

## Drain and destroy

For a run that staged a worker, complete these steps even if client validation
failed. The first command is also the emergency stop for new submissions.

```bash
python3 -B Preview/hosted/beta.py "$run" pause
python3 -B Preview/hosted/beta.py "$run" drain
python3 -B Preview/hosted/beta.py "$run" receipts
```

Require `drained`, zero outstanding servers and zero unconfirmed operations.
The worker stops, retires known targets and verifies the dedicated workspace
is empty twice after checking trace ownership. The operator records `drained`
before removing the mounted key and clearing `provider-pending`. For a
successful preview, check the final receipt is `removed` with the original
server and revision. Preserve a private copy of the ready receipt before
exporting again if needed. Revoke a trial-only control key after cleanup.

Once client sessions, provider resources and recovery checks are accounted
for, destroy the exact stack. A client-only run skips the worker steps.
**Destruction deletes the database, automated backups and all versions in
all three buckets, including the recovery archive.**

```bash
python3 -B Preview/hosted/beta.py "$run" destroy
python3 -B Preview/hosted/audit.py "$run"
```

Require `DELETE_COMPLETE` from both commands. The read-only audit recognizes
`Mode=self-service-v1` and checks the deleted stack's original identifiers.
It requires all resources marked deleted, all three buckets absent, both
hosts terminated or absent, no attached or stack-tagged volumes, and both
roles and alarms gone. It checks the original HTTP API ID and load balancer
ARN and verifies that no RDS instance, snapshot or retained automated
backup remains for the exact database name in Ohio.

Access errors, incomplete results and unexpected service responses leave
teardown unconfirmed. Preserve the run directory, investigate the affected
resource and repeat the audit after deletion settles. A successful audit
covers the stack resources above. Keep the separate provider drain proof.
If an automated snapshot still appears after stack deletion, keep the
run directory and repeat the read-only audit. The live rehearsal took
several minutes to show an empty snapshot inventory. Investigate any
persistent resource by its exact stack identity before acting.

Retain only approved, redacted evidence. Remove private scratch files, test
profiles and temporary images after final verification. The original
operator credential file is outside the run directory.

## Recover from interruption

- **Provisioning.** For a lost create reply, inspect the random name in
  `intent` and CloudFormation events. Never repeat `up` on the same directory.
  For lost SSH access, repeat `connect` within the time window. Preserve host
  verification. Avoid rerunning `stage` or `setup` over live services.
- **Web or client.** `beta.py "$run" restart` restarts the web container.
  Expect outstanding phone codes to expire and recheck readiness. After
  interrupted enrollment, use the original `clients.json` and repeat the
  Swift command with `B4_HOSTED_RESUME=yes` as described in [MAC.md](MAC.md).
  If either session ended, reconcile the Hub and worker before proceeding.
- **Worker.** `beta.py "$run" resume` stops and restarts the supervised worker
  on its existing host with its current mounted grant. It preserves the
  ledger and pause setting. It requires pending cleanup and a valid original
  mount. Never retry a missing creation or publication receipt as a new job.
- **Cleanup.** On `unconfirmed`, `inventory-unconfirmed` or host loss, retain
  the original grant, seed, receipts and stack. Compare the dedicated
  workspace with the ledger before attempting further cleanup. Never infer
  ownership from a prefix or bypass the pending marker. If key removal lost
  its acknowledgment after a confirmed drain, repeat `drain` to finish from
  the saved proof. If stack deletion was interrupted, repeat `destroy` for
  the original run and verify the result.
